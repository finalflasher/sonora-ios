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
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "3.3.4"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "37"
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
                LazyVStack(alignment: .leading, spacing: SonoraMetrics.sectionSpacing) {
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
                        .buttonStyle(SonoraPressButtonStyle())
                        .padding(.horizontal, SonoraMetrics.pageMargin)
                    }

                    // Recently Played Quick Grid
                    if !library.recentlyPlayed.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Jump Back In")
                                .font(.title2.weight(.bold))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .padding(.horizontal, SonoraMetrics.pageMargin)

                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: SonoraMetrics.cardSpacing) {
                                    ForEach(library.recentlyPlayed.prefix(12)) { track in
                                        AlbumCardView(track: track, size: SonoraMetrics.cardSize) {
                                            player.play(track: track, in: library.recentlyPlayed)
                                        }
                                    }
                                }
                                .scrollTargetLayout()
                                .padding(.horizontal, SonoraMetrics.pageMargin)
                            }
                            .scrollTargetBehavior(.viewAligned)
                        }
                    }

                    // Signed-In YouTube Music Likes
                    if !ytLikedSongs.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(alignment: .firstTextBaseline) {
                                Text("Liked Songs")
                                    .font(.title2.weight(.bold))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: 8)
                                Button {
                                    if let first = ytLikedSongs.first {
                                        player.play(track: first, in: ytLikedSongs)
                                    }
                                } label: {
                                    Label("Play All", systemImage: "play.fill")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.black)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 7)
                                        .background(Color.white, in: Capsule())
                                }
                                .buttonStyle(SonoraPressButtonStyle())
                            }
                            .padding(.horizontal, SonoraMetrics.pageMargin)

                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: SonoraMetrics.cardSpacing) {
                                    ForEach(ytLikedSongs.prefix(18)) { track in
                                        AlbumCardView(track: track, size: SonoraMetrics.cardSize) {
                                            player.play(track: track, in: ytLikedSongs)
                                        }
                                    }
                                }
                                .scrollTargetLayout()
                                .padding(.horizontal, SonoraMetrics.pageMargin)
                            }
                            .scrollTargetBehavior(.viewAligned)
                        }
                    }

                    // Signed-In YT Music Playlists & Albums
                    let collections = ytPlaylists + ytAlbums
                    if !collections.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Playlists & Albums")
                                .font(.title2.weight(.bold))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .padding(.horizontal, SonoraMetrics.pageMargin)

                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: SonoraMetrics.cardSpacing) {
                                    ForEach(collections.prefix(16)) { item in
                                        NavigationLink {
                                            YTCollectionDetailView(item: item)
                                        } label: {
                                            VStack(alignment: .leading, spacing: 6) {
                                                ArtworkImageView(url: item.highResArtworkURL, cornerRadius: SonoraMetrics.cardRadius)
                                                    .frame(width: SonoraMetrics.cardSize, height: SonoraMetrics.cardSize)
                                                    .overlay(
                                                        RoundedRectangle(cornerRadius: SonoraMetrics.cardRadius, style: .continuous)
                                                            .stroke(.white.opacity(0.10), lineWidth: 0.6)
                                                    )
                                                    .shadow(color: .black.opacity(0.38), radius: 10, y: 5)
                                                Text(item.title)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(.white)
                                                    .lineLimit(1)
                                                    .truncationMode(.tail)
                                                    .frame(width: SonoraMetrics.cardSize, alignment: .leading)
                                                Text(item.subtitle.isEmpty ? (item.isAlbum ? "Album" : "Playlist") : item.subtitle)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                                    .truncationMode(.tail)
                                                    .frame(width: SonoraMetrics.cardSize, alignment: .leading)
                                            }
                                        }
                                        .buttonStyle(SonoraPressButtonStyle())
                                    }
                                }
                                .scrollTargetLayout()
                                .padding(.horizontal, SonoraMetrics.pageMargin)
                            }
                            .scrollTargetBehavior(.viewAligned)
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
                                    .font(.title2.weight(.bold))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .padding(.horizontal, SonoraMetrics.pageMargin)

                                ScrollView(.horizontal, showsIndicators: false) {
                                    LazyHStack(spacing: SonoraMetrics.cardSpacing) {
                                        ForEach(section.tracks) { track in
                                            AlbumCardView(track: track, size: SonoraMetrics.cardSize) {
                                                player.play(track: track, in: section.tracks)
                                            }
                                        }
                                    }
                                    .scrollTargetLayout()
                                    .padding(.horizontal, SonoraMetrics.pageMargin)
                                }
                                .scrollTargetBehavior(.viewAligned)
                            }
                        }
                    }

                    Spacer(minLength: 148)
                }
                .padding(.top, 8)
            }
            .background(SonoraSurface.canvasBackground(oledBlack: library.oledBlackMode).ignoresSafeArea())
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
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.92))
                    }
                    .accessibilityLabel("Audio Engine & EQ")

                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: auth.isSignedIn ? "person.crop.circle.fill.badge.checkmark" : "person.crop.circle")
                            .font(.title3)
                            .foregroundStyle(player.accentColor)
                    }
                    .accessibilityLabel("Settings")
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
                    .truncationMode(.tail)
                    .frame(width: size, alignment: .leading)

                Text(track.artist)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: size, alignment: .leading)
            }
        }
        .buttonStyle(SonoraPressButtonStyle())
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
    @ObservedObject var saavnAuth = JioSaavnAuthManager.shared
    @Environment(\.dismiss) var dismiss
    @State private var showLogin = false
    @State private var showSaavnLogin = false
    @State private var showLogs = false
    @State private var showEQ = false

    private var appVersionDisplay: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "3.3.4"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "37"
        return "\(short) (Build \(build))"
    }

    var body: some View {
        NavigationStack {
            List {
                // MARK: - YouTube Music Account
                Section {
                    HStack(spacing: 14) {
                        ZStack {
                            Circle()
                                .fill(auth.isSignedIn ? Color.green.opacity(0.18) : Color.secondary.opacity(0.16))
                                .frame(width: 44, height: 44)
                            Image(systemName: auth.isSignedIn ? "checkmark.seal.fill" : "person.crop.circle.fill")
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(auth.isSignedIn ? Color.green : Color.secondary)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(auth.accountLabel)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .truncationMode(.tail)
                            if auth.isSignedIn {
                                Text("Two-Way Like & Library Sync active")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                    .truncationMode(.tail)
                            }
                        }
                        .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
                    }
                    .padding(.vertical, 4)

                    if auth.isSignedIn {
                        Button(role: .destructive) {
                            auth.signOut()
                        } label: {
                            HStack(spacing: 12) {
                                settingsIconTile("rectangle.portrait.and.arrow.right", color: .red)
                                Text("Sign Out")
                                    .font(.body)
                                    .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
                            }
                        }
                    } else {
                        Button {
                            showLogin = true
                        } label: {
                            HStack(spacing: 12) {
                                settingsIconTile("arrow.right.circle.fill", color: player.accentColor)
                                Text("Sign in to YouTube Music")
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(player.accentColor)
                                    .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                } header: {
                    Text("YouTube Music Account")
                }

                // MARK: - JioSaavn Account (320 kbps Pro)
                Section {
                    HStack(spacing: 14) {
                        ZStack {
                            Circle()
                                .fill(
                                    saavnAuth.entitlementState == .pro ? Color.green.opacity(0.18) :
                                    saavnAuth.entitlementState == .expired ? Color.orange.opacity(0.18) :
                                    saavnAuth.isSignedIn ? Color.teal.opacity(0.18) :
                                    Color.secondary.opacity(0.16)
                                )
                                .frame(width: 44, height: 44)
                            Image(systemName:
                                saavnAuth.entitlementState == .pro ? "checkmark.seal.fill" :
                                saavnAuth.entitlementState == .expired ? "exclamationmark.triangle.fill" :
                                saavnAuth.isSignedIn ? "music.note.house.fill" : "person.crop.circle.fill"
                            )
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(
                                    saavnAuth.entitlementState == .pro ? Color.green :
                                    saavnAuth.entitlementState == .expired ? Color.orange :
                                    saavnAuth.isSignedIn ? Color.teal : Color.secondary
                                )
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(saavnAuth.accountLabel)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .truncationMode(.tail)
                            if saavnAuth.entitlementState == .pro {
                                Text("JioSaavn Pro verified · 320 kbps AAC active")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            } else if saavnAuth.entitlementState == .expired {
                                Text("Session expired — sign in again for 320 kbps")
                                    .font(.footnote)
                                    .foregroundStyle(.orange)
                            } else if saavnAuth.isSignedIn {
                                Text("Session attached to JioSaavn streams & downloads")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("Sign in with your JioSaavn Pro account for authorized 320 kbps AAC")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
                    }
                    .padding(.vertical, 4)

                    if saavnAuth.isSignedIn {
                        Button {
                            Task { await saavnAuth.refreshEntitlementIfNeeded(force: true) }
                        } label: {
                            HStack(spacing: 12) {
                                settingsIconTile("arrow.clockwise.circle.fill", color: .teal)
                                Text(saavnAuth.isRefreshingEntitlement ? "Refreshing Session..." : "Refresh JioSaavn Session")
                                    .font(.body)
                                    .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
                            }
                        }
                        .disabled(saavnAuth.isRefreshingEntitlement)

                        if saavnAuth.entitlementState == .expired {
                            Button {
                                showSaavnLogin = true
                            } label: {
                                HStack(spacing: 12) {
                                    settingsIconTile("arrow.right.circle.fill", color: player.accentColor)
                                    Text("Sign in to JioSaavn Again")
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(player.accentColor)
                                        .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
                                }
                            }
                        }

                        Button(role: .destructive) {
                            saavnAuth.signOut()
                        } label: {
                            HStack(spacing: 12) {
                                settingsIconTile("rectangle.portrait.and.arrow.right", color: .red)
                                Text("Sign Out of JioSaavn")
                                    .font(.body)
                                    .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
                            }
                        }
                    } else {
                        Button {
                            showSaavnLogin = true
                        } label: {
                            HStack(spacing: 12) {
                                settingsIconTile("arrow.right.circle.fill", color: player.accentColor)
                                Text("Sign in to JioSaavn")
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(player.accentColor)
                                    .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                } header: {
                    Text("JioSaavn Account")
                }

                // MARK: - Audio & Streaming
                Section {
                    settingsToggleRow(
                        title: "Max Quality (320 kbps JioSaavn + YT)",
                        icon: "hifispeaker.fill",
                        color: player.accentColor,
                        isOn: $library.preferMaxQuality
                    )
                    settingsToggleRow(
                        title: "SponsorBlock Auto-Skip",
                        icon: "forward.end.alt.fill",
                        color: .orange,
                        isOn: $library.sponsorBlockEnabled
                    )
                    settingsToggleRow(
                        title: "Autoplay Queue",
                        icon: "infinity",
                        color: .indigo,
                        isOn: $library.autoplayEnabled
                    )
                    settingsToggleRow(
                        title: "Play YouTube Videos as Audio",
                        icon: "waveform",
                        color: .red,
                        isOn: $library.allowYouTubeVideosAsAudio
                    )
                    settingsToggleRow(
                        title: "Filter AI Covers & Voice Clones",
                        icon: "sparkles",
                        color: .purple,
                        isOn: $library.filterAICovers
                    )
                    .onChange(of: library.filterAICovers) { _, enabled in
                        player.handleFilterAICoversChanged(enabled: enabled)
                    }

                    Button {
                        showEQ = true
                    } label: {
                        HStack(spacing: 12) {
                            settingsIconTile("slider.vertical.3", color: .blue)
                            Text("10-Band EQ, Crossfade & Sleep Timer")
                                .font(.body)
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .layoutPriority(1)
                                .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
                            Spacer(minLength: 8)
                            Text(library.eqPreset.rawValue)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                } header: {
                    Text("Audio & Streaming")
                } footer: {
                    Text("Equalizer profiles are saved automatically per connected output device.")
                }

                // MARK: - Appearance
                Section {
                    settingsToggleRow(
                        title: "Pure OLED Black Mode",
                        icon: "moon.fill",
                        color: .indigo,
                        isOn: $library.oledBlackMode
                    )
                    settingsToggleRow(
                        title: "Audio Spectrum Visualizer",
                        icon: "waveform.path",
                        color: .teal,
                        isOn: $library.showAudioVisualizer
                    )
                    settingsToggleRow(
                        title: "Dynamic Island Visualizer",
                        icon: "capsule.portrait.fill",
                        color: .cyan,
                        isOn: $library.dynamicIslandEnabled
                    )
                    settingsToggleRow(
                        title: "Seekbar Scrub Haptics",
                        icon: "hand.tap.fill",
                        color: .mint,
                        isOn: $library.scrubHapticsEnabled
                    )
                } header: {
                    Text("Appearance")
                }

                // MARK: - Diagnostics
                Section {
                    Button {
                        showLogs = true
                    } label: {
                        HStack(spacing: 12) {
                            settingsIconTile("terminal.fill", color: .gray)
                            Text("Live Logs & Copy Console")
                                .font(.body)
                                .foregroundStyle(.primary)
                                .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                } header: {
                    Text("Diagnostics")
                }

                // MARK: - About Sonora
                Section {
                    settingsInfoRow(title: "Version", value: appVersionDisplay, icon: "info.circle.fill", color: .blue)
                    settingsInfoRow(title: "Audio Engine", value: "AVAudioEngine + 10-Band EQ", icon: "cpu.fill", color: .purple)
                    settingsInfoRow(title: "Offline Tracks", value: "\(library.downloadedIDs.count)", icon: "arrow.down.circle.fill", color: .green)
                } header: {
                    Text("About Sonora")
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(library.oledBlackMode ? .hidden : .automatic)
            .background((library.oledBlackMode ? Color.black : Color(UIColor.systemGroupedBackground)).ignoresSafeArea())
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .sheet(isPresented: $showLogin) {
                YouTubeLoginSheet()
            }
            .sheet(isPresented: $showSaavnLogin) {
                JioSaavnLoginSheet()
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

    private func settingsIconTile(_ systemName: String, color: Color) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 29, height: 29)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .accessibilityHidden(true)
    }

    private func settingsToggleRow(title: String, icon: String, color: Color, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            settingsIconTile(icon, color: color)
            Toggle(isOn: isOn) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .tint(player.accentColor)
            .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
        }
    }

    private func settingsInfoRow(title: String, value: String, icon: String, color: Color) -> some View {
        HStack(spacing: 12) {
            settingsIconTile(icon, color: color)
            Text(title)
                .font(.body)
                .foregroundStyle(.primary)
                .layoutPriority(1)
                .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
            Spacer(minLength: 8)
            Text(value)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.tail)
                .multilineTextAlignment(.trailing)
        }
    }
}
