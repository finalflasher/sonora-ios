import SwiftUI

struct HomeView: View {
    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore
    @ObservedObject var auth = YouTubeAuthManager.shared

    @State private var sections: [HomeSection] = []
    @State private var ytLikedSongs: [Track] = []
    @State private var isLoading: Bool = false
    @State private var showSettings: Bool = false
    @State private var showLogin: Bool = false

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    if !auth.isSignedIn {
                        Button {
                            showLogin = true
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "person.crop.circle.badge.plus")
                                    .font(.title2)
                                    .foregroundStyle(Color(red: 0.98, green: 0.18, blue: 0.28))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Sign in to YouTube Music")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                    Text("Unlock Liked Songs & smoother ad-free streaming")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(14)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .stroke(.white.opacity(0.14), lineWidth: 0.7)
                            )
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal)
                    }

                    if !ytLikedSongs.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Your YouTube Music Likes")
                                .font(.title2.bold())
                                .padding(.horizontal)

                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 14) {
                                    ForEach(ytLikedSongs.prefix(15)) { track in
                                        AlbumCardView(track: track, size: 154) {
                                            player.play(track: track, in: ytLikedSongs)
                                        }
                                    }
                                }
                                .padding(.horizontal)
                            }
                        }
                    }

                    if !library.recentlyPlayed.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Recently Played")
                                .font(.title2.bold())
                                .padding(.horizontal)

                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 14) {
                                    ForEach(library.recentlyPlayed.prefix(12)) { track in
                                        AlbumCardView(track: track, size: 148) {
                                            player.play(track: track, in: library.recentlyPlayed)
                                        }
                                    }
                                }
                                .padding(.horizontal)
                            }
                        }
                    }

                    if isLoading && sections.isEmpty {
                        VStack(spacing: 14) {
                            ProgressView()
                                .tint(Color(red: 0.98, green: 0.18, blue: 0.28))
                            Text("Loading fresh picks...")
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
                                            .font(.caption2.weight(.semibold))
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

                    Spacer(minLength: 90)
                }
                .padding(.top, 8)
            }
            .refreshable {
                await loadHome(force: true)
            }
            .navigationTitle("Home")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: auth.isSignedIn ? "person.crop.circle.fill.badge.checkmark" : "person.crop.circle")
                            .font(.title3)
                            .foregroundStyle(Color(red: 0.98, green: 0.18, blue: 0.28))
                    }
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsSheetView()
                    .environmentObject(library)
            }
            .sheet(isPresented: $showLogin) {
                YouTubeLoginSheet()
            }
            .onChange(of: auth.isSignedIn) { _, signedIn in
                if signedIn {
                    Task {
                        ytLikedSongs = await YouTubeMusicService.shared.fetchLikedMusic()
                    }
                } else {
                    ytLikedSongs = []
                }
            }
            .task {
                if sections.isEmpty {
                    await loadHome(force: false)
                }
                if auth.isSignedIn && ytLikedSongs.isEmpty {
                    ytLikedSongs = await YouTubeMusicService.shared.fetchLikedMusic()
                }
            }
        }
    }

    private func loadHome(force: Bool) async {
        guard !isLoading || force else { return }
        isLoading = true
        let fetched = await YouTubeMusicService.shared.fetchHomeSections(filterAI: library.filterAICovers)
        sections = fetched
        if auth.isSignedIn {
            ytLikedSongs = await YouTubeMusicService.shared.fetchLikedMusic()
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
                ArtworkImageView(url: track.highResArtworkURL, cornerRadius: 12)
                    .frame(width: size, height: size)
                    .shadow(color: .black.opacity(0.35), radius: 8, y: 4)

                Text(track.title)
                    .font(.subheadline.weight(.medium))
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
    @EnvironmentObject var library: LibraryStore
    @ObservedObject var auth = YouTubeAuthManager.shared
    @Environment(\.dismiss) var dismiss
    @State private var showLogin = false
    @State private var showLogs = false

    var body: some View {
        NavigationStack {
            Form {
                Section("YouTube Music Account") {
                    HStack {
                        Image(systemName: auth.isSignedIn ? "checkmark.seal.fill" : "person.crop.circle")
                            .foregroundStyle(auth.isSignedIn ? .green : .secondary)
                        Text(auth.accountLabel)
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
                                .foregroundStyle(Color(red: 0.98, green: 0.18, blue: 0.28))
                        }
                    }
                }

                Section("Playback & Discovery") {
                    Toggle("Autoplay Radio Queue", isOn: $library.autoplayEnabled)
                    Toggle("Filter AI Covers & Voice Clones", isOn: $library.filterAICovers)
                }

                Section("Diagnostics") {
                    Button {
                        showLogs = true
                    } label: {
                        Label("Live Logs & Copy Console", systemImage: "terminal")
                    }
                }

                Section("About Sonora") {
                    LabeledContent("Version", value: "1.1.0 (Build 2)")
                    LabeledContent("Dynamic Island", value: "Live Activity Enabled")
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
        }
    }
}
