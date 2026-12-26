import SwiftUI

struct HomeView: View {
    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore
    @ObservedObject var auth = YouTubeAuthManager.shared

    @State private var sections: [HomeSection] = []
    @State private var ytLikedSongs: [Track] = []
    @State private var ytPlaylists: [YTCollectionItem] = []
    @State private var ytAlbums: [YTCollectionItem] = []
    @State private var isLoading: Bool = false
    @State private var showSettings: Bool = false
    @State private var showEQ: Bool = false
    @State private var showLogin: Bool = false

    private var appVersionDisplay: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.3.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "8"
        return "\(short) (Build \(build))"
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5..<12: return "Good Morning"
        case 12..<17: return "Good Afternoon"
        case 17..<22: return "Good Evening"
        default: return "Late Night"
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 26) {
                    // Minimalist Sign-in Pill
                    if !auth.isSignedIn {
                        Button {
                            showLogin = true
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "person.crop.circle")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(player.accentColor)
                                Text("Connect YouTube Music")
                                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                                    .foregroundStyle(.white.opacity(0.92))
                                Spacer()
                                Text("320 kbps HQ")
                                    .font(.system(size: 11, weight: .medium, design: .rounded))
                                    .foregroundStyle(.white.opacity(0.48))
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.38))
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(.white.opacity(0.06), in: Capsule())
                            .overlay(Capsule().stroke(.white.opacity(0.10), lineWidth: 0.6))
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal)
                    }

                    // Recently Played Quick Grid
                    if !library.recentlyPlayed.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Jump Back In")
                                .font(.title2.bold())
                                .padding(.horizontal)

                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 14) {
                                    ForEach(library.recentlyPlayed.prefix(12)) { track in
                                        AlbumCardView(track: track, size: 150) {
                                            player.play(track: track, in: library.recentlyPlayed)
                                        }
                                    }
                                }
                                .padding(.horizontal)
                            }
                        }
                    }

                    // Signed-In YouTube Music Likes
                    if !ytLikedSongs.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("Liked Songs")
                                    .font(.system(size: 21, weight: .bold, design: .rounded))
                                Spacer()
                                Button {
                                    if let first = ytLikedSongs.first {
                                        player.play(track: first, in: ytLikedSongs)
                                    }
                                } label: {
                                    Label("Play All", systemImage: "play.fill")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.black)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(Color.white, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal)

                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 14) {
                                    ForEach(ytLikedSongs.prefix(18)) { track in
                                        AlbumCardView(track: track, size: 156) {
                                            player.play(track: track, in: ytLikedSongs)
                                        }
                                    }
                                }
                                .padding(.horizontal)
                            }
                        }
                    }

                    // Signed-In YT Music Playlists & Albums
                    let collections = ytPlaylists + ytAlbums
                    if !collections.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Playlists & Albums")
                                .font(.system(size: 21, weight: .bold, design: .rounded))
                            .padding(.horizontal)

                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 14) {
                                    ForEach(collections.prefix(16)) { item in
                                        NavigationLink {
                                            YTCollectionDetailView(item: item)
                                        } label: {
                                            VStack(alignment: .leading, spacing: 6) {
                                                ArtworkImageView(url: item.highResArtworkURL, cornerRadius: 14)
                                                    .frame(width: 152, height: 152)
                                                    .shadow(color: .black.opacity(0.38), radius: 8, y: 4)
                                                Text(item.title)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(.white)
                                                    .lineLimit(1)
                                                    .frame(width: 152, alignment: .leading)
                                                Text(item.subtitle.isEmpty ? (item.isAlbum ? "Album" : "Playlist") : item.subtitle)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                                    .frame(width: 152, alignment: .leading)
                                            }
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal)
                            }
                        }
                    }

                    // Personalized / Curated Discovery Shelves
                    if isLoading && sections.isEmpty {
                        VStack(spacing: 12) {
                            ProgressView()
                                .tint(player.accentColor)
                            Text("Loading...")
                                .font(.system(size: 13, weight: .medium, design: .rounded))
                                .foregroundStyle(.white.opacity(0.55))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 64)
                    } else if sections.isEmpty {
                        VStack(spacing: 12) {
                            Text("Couldn't load feed")
                                .font(.system(size: 15, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white.opacity(0.75))
                            Button {
                                Task { await loadHome(force: true) }
                            } label: {
                                Text("Retry")
                                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 8)
                                    .background(player.accentColor, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 64)
                    } else {
                        ForEach(sections) { section in
                            VStack(alignment: .leading, spacing: 12) {
                                Text(section.title)
                                    .font(.system(size: 21, weight: .bold, design: .rounded))
                                    .padding(.horizontal)

                                ScrollView(.horizontal, showsIndicators: false) {
                                    LazyHStack(spacing: 14) {
                                        ForEach(section.tracks) { track in
                                            AlbumCardView(track: track, size: 156) {
                                                player.play(track: track, in: section.tracks)
                                            }
                                        }
                                    }
                                    .padding(.horizontal)
                                }
                            }
                        }
                    }

                    Spacer(minLength: 148)
                }
                .padding(.top, 8)
            }
            .background((library.oledBlackMode ? Color.black : Color(red: 0.035, green: 0.035, blue: 0.045)).ignoresSafeArea())
            .overlay(ProgressiveTopBlurOverlay())
            .refreshable {
                // Run in unstructured Task so releasing pull-to-refresh never cancels URLSession!
                await Task {
                    await loadHome(force: true)
                }.value
            }
            .navigationTitle(greeting)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showEQ = true
                    } label: {
                        Image(systemName: "slider.vertical.3")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.9))
                    }

                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: auth.isSignedIn ? "person.crop.circle.fill.badge.checkmark" : "person.crop.circle")
                            .font(.title3)
                            .foregroundStyle(player.accentColor)
                    }
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsSheetView()
                    .environmentObject(player)
                    .environmentObject(library)
            }
            .sheet(isPresented: $showEQ) {
                EqualizerSheetView()
                    .environmentObject(player)
                    .environmentObject(library)
            }
            .sheet(isPresented: $showLogin) {
                YouTubeLoginSheet()
            }
            .onChange(of: auth.isSignedIn) { _, signedIn in
                if signedIn {
                    Task { await loadHome(force: true) }
                } else {
                    ytLikedSongs = []
                    ytPlaylists = []
                    ytAlbums = []
                }
            }
            .task {
                if sections.isEmpty {
                    await loadHome(force: false)
                }
            }
        }
    }

    private func loadHome(force: Bool) async {
        guard !isLoading || force else { return }
        isLoading = true
        defer { isLoading = false }

        let filterAI = library.filterAICovers
        let signedIn = auth.isSignedIn

        let result = await Task.detached(priority: .userInitiated) {
            async let fetchedSections = YouTubeMusicService.shared.fetchPersonalizedHome(filterAI: filterAI)
            if signedIn {
                async let liked = YouTubeMusicService.shared.fetchLikedMusic()
                async let pls = YouTubeMusicService.shared.fetchUserPlaylists()
                async let albs = YouTubeMusicService.shared.fetchUserAlbums()
                return await (fetchedSections, liked, pls, albs)
            } else {
                let s = await fetchedSections
                return (s, [Track](), [YTCollectionItem](), [YTCollectionItem]())
            }
        }.value

        // Never wipe existing feed if a refresh fails or returns empty
        if !result.0.isEmpty {
            sections = result.0
        }
        if signedIn {
            if !result.1.isEmpty {
                ytLikedSongs = result.1
                library.mergeYTLikedSongs(result.1)
            }
            if !result.2.isEmpty { ytPlaylists = result.2 }
            if !result.3.isEmpty { ytAlbums = result.3 }
        }
    }
}

struct AlbumCardView: View {
    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore
    let track: Track
    let size: CGFloat
    let onTap: () -> Void

    @State private var showPlaylistPicker: Bool = false
    @State private var showArtistSheet: Bool = false
    @State private var showAlbumSheet: Bool = false

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 6) {
                ArtworkImageView(url: track.highResArtworkURL, cornerRadius: 14)
                    .frame(width: size, height: size)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(.white.opacity(0.10), lineWidth: 0.6)
                    )
                    .shadow(color: .black.opacity(0.38), radius: 10, y: 5)

                Text(track.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .frame(width: size, alignment: .leading)

                Text(track.artist)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: size, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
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

struct SettingsSheetView: View {
    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore
    @ObservedObject var auth = YouTubeAuthManager.shared
    @Environment(\.dismiss) var dismiss
    @State private var showLogin = false
    @State private var showLogs = false
    @State private var showEQ = false

    private var appVersionDisplay: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.3.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "8"
        return "\(short) (Build \(build))"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("YouTube Music Account") {
                    HStack {
                        Image(systemName: auth.isSignedIn ? "checkmark.seal.fill" : "person.crop.circle")
                            .foregroundStyle(auth.isSignedIn ? .green : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(auth.accountLabel)
                            if auth.isSignedIn {
                                Text("Two-Way Like & Library Sync active")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if auth.isSignedIn {
                        Button("Sign Out", role: .destructive) {
                            auth.signOut()
                        }
                    } else {
                        Button {
                            showLogin = true
                        } label: {
                            Label("Sign in to YouTube Music", systemImage: "arrow.right.circle.fill")
                                .foregroundStyle(player.accentColor)
                        }
                    }
                }

                Section("Audio & Streaming") {
                    Toggle("Max Quality (320 kbps JioSaavn + YT)", isOn: $library.preferMaxQuality)
                    Toggle("SponsorBlock Auto-Skip", isOn: $library.sponsorBlockEnabled)
                    Toggle("Autoplay Queue", isOn: $library.autoplayEnabled)
                    Toggle("Play YouTube Videos as Audio", isOn: $library.allowYouTubeVideosAsAudio)
                    Toggle("Filter AI Covers & Voice Clones", isOn: $library.filterAICovers)

                    Button {
                        showEQ = true
                    } label: {
                        HStack {
                            Label("10-Band EQ, Crossfade & Sleep Timer", systemImage: "slider.vertical.3")
                            Spacer()
                            Text(library.eqPreset.rawValue)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("Appearance") {
                    Toggle("Pure OLED Black Mode", isOn: $library.oledBlackMode)
                    Toggle("Audio Spectrum Visualizer", isOn: $library.showAudioVisualizer)
                    Toggle("Dynamic Island Visualizer", isOn: $library.dynamicIslandEnabled)
                    Toggle("Seekbar Scrub Haptics", isOn: $library.scrubHapticsEnabled)
                }

                Section("Diagnostics") {
                    Button {
                        showLogs = true
                    } label: {
                        Label("Live Logs & Copy Console", systemImage: "terminal")
                    }
                }

                Section("About Sonora") {
                    LabeledContent("Version", value: appVersionDisplay)
                    LabeledContent("Audio Engine", value: "AVAudioEngine + 10-Band EQ")
                    LabeledContent("Offline Tracks", value: "\(library.downloadedIDs.count)")
                }
            }
            .scrollContentBackground(library.oledBlackMode ? .hidden : .automatic)
            .background((library.oledBlackMode ? Color.black : Color(UIColor.systemGroupedBackground)).ignoresSafeArea())
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showLogin) {
                YouTubeLoginSheet()
            }
            .sheet(isPresented: $showLogs) {
                LogsView()
            }
            .sheet(isPresented: $showEQ) {
                EqualizerSheetView()
                    .environmentObject(player)
                    .environmentObject(library)
            }
        }
        .tint(player.accentColor)
    }
}
