import SwiftUI

struct ExploreView: View {
    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore

    @State private var loadingMoodID: UUID?

    private let moods: [MoodCategory] = [
        MoodCategory(title: "Bollywood Hits", query: "Bollywood top hits official audio", icon: "sparkles", gradientHex: ["FA233B", "FF6A5B"]),
        MoodCategory(title: "Punjabi Drive", query: "Punjabi hits Karan Aujla Diljit Dosanjh", icon: "car.fill", gradientHex: ["FF9500", "FF3B30"]),
        MoodCategory(title: "Late Night Chill", query: "Hindi chill acoustic unplugged", icon: "moon.stars.fill", gradientHex: ["5856D6", "1D1E42"]),
        MoodCategory(title: "Workout Energy", query: "High energy workout gym hip hop", icon: "flame.fill", gradientHex: ["FF2D55", "9C1AFF"]),
        MoodCategory(title: "Indie India", query: "Indian indie Prateek Kuhad Anuv Jain", icon: "guitars.fill", gradientHex: ["00B4DB", "0083B0"]),
        MoodCategory(title: "90s & 2000s Gold", query: "90s 2000s Bollywood evergreen songs", icon: "opticaldisc.fill", gradientHex: ["F7971E", "C94B4B"]),
        MoodCategory(title: "Lo-Fi Focus", query: "Lofi hip hop study beats chill", icon: "headphones", gradientHex: ["2B5876", "4E4376"]),
        MoodCategory(title: "Hip-Hop & Rap", query: "Desi hip hop Divine Raftaar KR$NA", icon: "waveform", gradientHex: ["1F1C2C", "928DAB"])
    ]

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Tap any station to start an instant ad-free radio mix.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal)

                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(moods) { mood in
                            Button {
                                launchStation(mood)
                            } label: {
                                ZStack(alignment: .bottomLeading) {
                                    LinearGradient(
                                        colors: mood.gradientHex.map { Color(hex: $0) },
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )

                                    VStack(alignment: .leading, spacing: 8) {
                                        HStack {
                                            Image(systemName: mood.icon)
                                                .font(.title2.weight(.semibold))
                                                .foregroundStyle(.white.opacity(0.92))
                                            Spacer()
                                            if loadingMoodID == mood.id {
                                                ProgressView()
                                                    .tint(.white)
                                                    .scaleEffect(0.85)
                                            }
                                        }
                                        Spacer()
                                        Text(mood.title)
                                            .font(.headline.bold())
                                            .foregroundStyle(.white)
                                            .multilineTextAlignment(.leading)
                                    }
                                    .padding(14)
                                }
                                .frame(height: 112)
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)

                    Spacer(minLength: 90)
                }
                .padding(.top, 6)
            }
            .navigationTitle("Radio")
        }
    }

    private func launchStation(_ mood: MoodCategory) {
        loadingMoodID = mood.id
        Task {
            let tracks = await YouTubeMusicService.shared.search(
                query: mood.query,
                filter: .songs,
                filterAI: library.filterAICovers
            )
            loadingMoodID = nil
            if let first = tracks.first {
                player.play(track: first, in: tracks)
            }
        }
    }
}
