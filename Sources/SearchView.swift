import SwiftUI

struct SearchView: View {
    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore

    @State private var query: String = ""
    @State private var filter: SearchFilter = .songs
    @State private var results: [Track] = []
    @State private var suggestions: [String] = []
    @State private var isSearching: Bool = false
    @State private var hasSubmitted: Bool = false
    @State private var suggestTask: Task<Void, Never>?
    @FocusState private var isSearchFocused: Bool

    private var canvasBg: Color {
        library.oledBlackMode ? Color.black : Color(red: 0.035, green: 0.035, blue: 0.045)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                // Header
                HStack {
                    Text("Search")
                        .font(.system(size: 32, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Spacer()
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)

                // Circular Capsule Search Bar
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(isSearchFocused ? player.accentColor : .white.opacity(0.55))

                    TextField(
                        "",
                        text: $query,
                        prompt: Text("Songs, artists, or YouTube link")
                            .foregroundStyle(.white.opacity(0.45))
                    )
                    .font(.system(size: 16, weight: .regular, design: .rounded))
                    .foregroundStyle(.white)
                    .tint(player.accentColor)
                    .focused($isSearchFocused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onSubmit {
                        runSearch()
                    }
                    .onChange(of: query) { _, newValue in
                        handleQueryChanged(newValue)
                    }

                    if !query.isEmpty {
                        Button {
                            query = ""
                            results = []
                            suggestions = []
                            hasSubmitted = false
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 17))
                                .foregroundStyle(.white.opacity(0.45))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .frame(height: 46)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(
                    Capsule()
                        .stroke(isSearchFocused ? player.accentColor.opacity(0.55) : .white.opacity(0.14), lineWidth: 0.9)
                )
                .padding(.horizontal, 16)

                // Circular Capsule Filter Pills
                HStack(spacing: 8) {
                    ForEach(SearchFilter.allCases) { f in
                        let active = (filter == f)
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.80)) {
                                filter = f
                            }
                            if !query.trimmingCharacters(in: .whitespaces).isEmpty && hasSubmitted {
                                runSearch()
                            }
                        } label: {
                            Text(f.rawValue)
                                .font(.system(size: 14, weight: active ? .semibold : .medium, design: .rounded))
                                .foregroundStyle(active ? .black : .white.opacity(0.75))
                                .padding(.horizontal, 18)
                                .padding(.vertical, 8)
                                .background(
                                    active ? AnyShapeStyle(player.accentColor) : AnyShapeStyle(.ultraThinMaterial),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule()
                                        .stroke(active ? Color.clear : .white.opacity(0.14), lineWidth: 0.7)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)

                // Body: Live Suggestions -> Loading -> Results -> Recent Searches -> Empty State
                if !suggestions.isEmpty && !hasSubmitted {
                    ScrollView(showsIndicators: false) {
                        LazyVStack(spacing: 0) {
                            ForEach(suggestions, id: \.self) { item in
                                HStack(spacing: 12) {
                                    Button {
                                        query = item
                                        isSearchFocused = false
                                        runSearch()
                                    } label: {
                                        HStack(spacing: 12) {
                                            Image(systemName: "magnifyingglass")
                                                .font(.system(size: 14, weight: .medium))
                                                .foregroundStyle(.white.opacity(0.45))
                                            Text(item)
                                                .font(.system(size: 16, weight: .regular, design: .rounded))
                                                .foregroundStyle(.white)
                                                .lineLimit(1)
                                            Spacer()
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        query = item
                                    } label: {
                                        Image(systemName: "arrow.up.left")
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(.white.opacity(0.38))
                                            .padding(6)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 18)
                                .padding(.vertical, 12)

                                Divider()
                                    .overlay(.white.opacity(0.08))
                                    .padding(.leading, 46)
                            }
                        }
                        .padding(.bottom, 150)
                    }
                    .scrollDismissesKeyboard(.interactively)
                } else if isSearching {
                    Spacer()
                    ProgressView("Searching...")
                        .tint(player.accentColor)
                        .foregroundStyle(.white.opacity(0.7))
                    Spacer()
                } else if !results.isEmpty {
                    List {
                        ForEach(results) { track in
                            TrackRowView(track: track) {
                                isSearchFocused = false
                                player.play(track: track, in: results)
                            }
                            .listRowBackground(library.oledBlackMode ? Color.black : Color(red: 0.05, green: 0.05, blue: 0.07))
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .scrollDismissesKeyboard(.interactively)
                    .safeAreaInset(edge: .bottom) {
                        Color.clear.frame(height: 144)
                    }
                } else if !library.recentSearches.isEmpty && query.trimmingCharacters(in: .whitespaces).isEmpty {
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Recent Searches")
                                .font(.system(size: 14, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white.opacity(0.55))
                                .padding(.horizontal, 18)
                                .padding(.top, 4)

                            ForEach(library.recentSearches, id: \.self) { recent in
                                Button {
                                    query = recent
                                    isSearchFocused = false
                                    runSearch()
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "clock.arrow.circlepath")
                                            .font(.system(size: 14))
                                            .foregroundStyle(.white.opacity(0.45))
                                        Text(recent)
                                            .font(.system(size: 16, design: .rounded))
                                            .foregroundStyle(.white)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 11)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Divider()
                                    .overlay(.white.opacity(0.07))
                                    .padding(.leading, 46)
                            }
                        }
                        .padding(.bottom, 150)
                    }
                } else {
                    Spacer()
                    ContentUnavailableView(
                        "Search Music",
                        systemImage: "magnifyingglass",
                        description: Text("Type a song or artist to see live suggestions.")
                    )
                    Spacer()
                }
            }
            .background(canvasBg.ignoresSafeArea())
            .overlay(ProgressiveTopBlurOverlay())
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private func handleQueryChanged(_ newValue: String) {
        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        hasSubmitted = false
        suggestTask?.cancel()

        if trimmed.count < 2 {
            suggestions = []
            if trimmed.isEmpty { results = [] }
            return
        }

        suggestTask = Task {
            try? await Task.sleep(nanoseconds: 180_000_000) // 180ms fast debounce
            guard !Task.isCancelled else { return }
            let fetched = await YouTubeMusicService.shared.fetchSearchSuggestions(query: trimmed)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if !self.hasSubmitted {
                    self.suggestions = fetched
                }
            }
        }
    }

    private func runSearch() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        suggestTask?.cancel()
        hasSubmitted = true
        suggestions = []
        isSearchFocused = false
        library.recordSearch(trimmed)
        isSearching = true
        Task {
            let found = await YouTubeMusicService.shared.search(
                query: trimmed,
                filter: filter,
                filterAI: library.filterAICovers,
                allowVideosAsAudio: library.allowYouTubeVideosAsAudio
            )
            results = found
            isSearching = false
        }
    }
}
