import SwiftUI

struct HomeView: View {
    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore

    @State private var sections: [HomeSection] = []
    @State private var isLoading: Bool = false
    @State private var showSettings: Bool = false

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 26) {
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
                        Image(systemName: "person.crop.circle")
                            .font(.title3)
                            .foregroundStyle(Color(red: 0.98, green: 0.18, blue: 0.28))
                    }
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsSheetView()
                    .environmentObject(library)
                    .presentationDetents([.medium])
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
        let fetched = await YouTubeMusicService.shared.fetchHomeSections(filterAI: library.filterAICovers)
        sections = fetched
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
    @Environment(\.dismiss) var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Playback & Discovery") {
                    Toggle("Autoplay Radio Queue", isOn: $library.autoplayEnabled)
                    Toggle("Filter AI Covers & Voice Clones", isOn: $library.filterAICovers)
                }

                Section("About Sonora") {
                    LabeledContent("Version", value: "1.0.0 (Build 1)")
                    LabeledContent("Backend", value: "YouTube Music InnerTube (Ad-Free)")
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
        }
    }
}
