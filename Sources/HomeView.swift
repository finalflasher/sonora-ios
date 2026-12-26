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

    private let accent = Color(red: 0.98, green: 0.18, blue: 0.28)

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
                    // Sign-in Banner
                    if !auth.isSignedIn {
                        Button {
                            showLogin = true
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "person.crop.circle.badge.plus")
                                    .font(.title2)
                                    .foregroundStyle(accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Connect YouTube Music")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                    Text("Sync Quick Picks, Liked Songs, Playlists & 256 kbps HQ")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(14)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .stroke(.white.opacity(0.14), lineWidth: 0.8)
                            )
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
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("TWO-WAY SYNCED")
                                        .font(.caption2.weight(.heavy))
                                        .tracking(1.2)
                                        .foregroundStyle(accent)
                                    Text("Your Liked Songs")
                                        .font(.title2.bold())
                                }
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
                            VStack(alignment: .leading, spacing: 2) {
                                Text("YOUTUBE MUSIC LIBRARY")
                                    .font(.caption2.weight(.heavy))
                                    .tracking(1.2)
                                    .foregroundStyle(.secondary)
                                Text("Your Playlists & Albums")
                                    .font(.title2.bold())
                            }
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
                        VStack(spacing: 14) {
                            ProgressView()
                                .tint(accent)
                            Text("Loading your sound...")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                    } else {
                        ForEach(sections) { section in
                            VStack(alignment: .leading, spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    if let sub = section.subtitle {
                                        Text(sub.uppercased())
                                            .font(.caption2.weight(.bold))
                                            .tracking(1.0)
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(section.title)
                                        .font(.title2.bold())
                                }
                                .padding(.horizontal)

                                ScrollView(.horizontal, showsIndicators: false) {
                                    LazyHStack(spacing: 14) {
                                        ForEach(section.tracks) { track in
                                            AlbumCardView(track: track, size: 162) {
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
            .background(library.oledBlackMode ? Color.black.ignoresSafeArea() : Color(red: 0.04, green: 0.04, blue: 0.06).ignoresSafeArea())
            .refreshable {
                await loadHome(force: true)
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
                            .foregroundStyle(accent)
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
        async let fetchedSections = YouTubeMusicService.shared.fetchPersonalizedHome(filterAI: library.filterAICovers)
        if auth.isSignedIn {
            async let liked = YouTubeMusicService.shared.fetchLikedMusic()
            async let pls = YouTubeMusicService.shared.fetchUserPlaylists()
            async let albs = YouTubeMusicService.shared.fetchUserAlbums()
            let (s, l, p, a) = await (fetchedSections, liked, pls, albs)
            sections = s
            ytLikedSongs = l
            ytPlaylists = p
            ytAlbums = a
            if !l.isEmpty {
                library.mergeYTLikedSongs(l)
            }
        } else {
            sections = await fetchedSections
        }
        isLoading = false
    }
}

struct AlbumCardView: View {
    let track: Track
    let size: CGFloat
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 6) {
                ArtworkImageView(url: track.highResArtworkURL, cornerRadius: 14)
                    .frame(width: size, height: size)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(.white.opacity(0.08), lineWidth: 0.6)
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

    private let accent = Color(red: 0.98, green: 0.18, blue: 0.28)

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
                                .foregroundStyle(accent)
                        }
                    }
                }

                Section("Audio & Streaming") {
                    Toggle("YT Music Max Quality (256 kbps AAC)", isOn: $library.preferMaxQuality)
                    Toggle("SponsorBlock Auto-Skip", isOn: $library.sponsorBlockEnabled)
                    Toggle("Autoplay Queue", isOn: $library.autoplayEnabled)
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
                }

                Section("Diagnostics") {
                    Button {
                        showLogs = true
                    } label: {
                        Label("Live Logs & Copy Console", systemImage: "terminal")
                    }
                }

                Section("About Sonora") {
                    LabeledContent("Version", value: "2.0.0 (Build 5)")
                    LabeledContent("Audio Engine", value: "AVAudioEngine + 10-Band EQ")
                    LabeledContent("Offline Tracks", value: "\(library.downloadedIDs.count)")
                }
            }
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
    }
}
