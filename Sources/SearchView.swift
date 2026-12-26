import SwiftUI

struct SearchView: View {
    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore

    @State private var query: String = ""
    @State private var filter: SearchFilter = .songs
    @State private var results: [Track] = []
    @State private var isSearching: Bool = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Filter", selection: $filter) {
                    ForEach(SearchFilter.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.bottom, 8)
                .onChange(of: filter) { _, _ in
                    if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                        runSearch()
                    }
                }

                if isSearching {
                    Spacer()
                    ProgressView("Searching YouTube Music...")
                        .tint(Color(red: 0.98, green: 0.18, blue: 0.28))
                    Spacer()
                } else if !results.isEmpty {
                    List {
                        ForEach(results) { track in
                            TrackRowView(track: track) {
                                player.play(track: track, in: results)
                            }
                            .listRowBackground(library.oledBlackMode ? Color.black : Color(red: 0.06, green: 0.06, blue: 0.09))
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .safeAreaInset(edge: .bottom) {
                        Color.clear.frame(height: 144)
                    }
                } else if !library.recentSearches.isEmpty {
                    List {
                        Section("Recent Searches") {
                            ForEach(library.recentSearches, id: \.self) { recent in
                                Button {
                                    query = recent
                                    runSearch()
                                } label: {
                                    HStack {
                                        Image(systemName: "clock.arrow.circlepath")
                                            .foregroundStyle(.secondary)
                                        Text(recent)
                                            .foregroundStyle(.white)
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                    .safeAreaInset(edge: .bottom) {
                        Color.clear.frame(height: 144)
                    }
                } else {
                    ContentUnavailableView(
                        "Search Music",
                        systemImage: "magnifyingglass",
                        description: Text("Search songs, artists, albums, or paste any YouTube link.")
                    )
                }
            }
            .background((library.oledBlackMode ? Color.black : Color(red: 0.035, green: 0.035, blue: 0.045)).ignoresSafeArea())
            .overlay(ProgressiveTopBlurOverlay())
            .navigationTitle("Search")
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Artists, Songs, Lyrics or YouTube URL")
            .onSubmit(of: .search) {
                runSearch()
            }
        }
    }

    private func runSearch() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        library.recordSearch(trimmed)
        isSearching = true
        Task {
            let found = await YouTubeMusicService.shared.search(
                query: trimmed,
                filter: filter,
                filterAI: library.filterAICovers
            )
            results = found
            isSearching = false
        }
    }
}
