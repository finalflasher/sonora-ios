import Foundation
import SwiftUI

@MainActor
final class LibraryStore: ObservableObject {
    @Published var savedTracks: [Track] = []
    @Published var favoriteIDs: Set<String> = []
    @Published var playlists: [UserPlaylist] = []
    @Published var recentlyPlayed: [Track] = []
    @Published var recentSearches: [String] = []
    @Published var downloadedIDs: Set<String> = []
    @Published var downloadingIDs: Set<String> = []

    // User preferences
    @Published var filterAICovers: Bool = true {
        didSet { saveState() }
    }
    @Published var autoplayEnabled: Bool = true {
        didSet { saveState() }
    }

    private struct PersistedState: Codable {
        var savedTracks: [Track]
        var favoriteIDs: [String]
        var playlists: [UserPlaylist]
        var recentlyPlayed: [Track]
        var recentSearches: [String]
        var filterAICovers: Bool
        var autoplayEnabled: Bool
    }

    private var stateURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("sonora_library.json")
    }

    private var offlineDir: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OfflineCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    init() {
        loadState()
        refreshDownloadedIDs()
    }

    func localAudioURL(for trackID: String) -> URL {
        offlineDir.appendingPathComponent("\(trackID).m4a")
    }

    func isDownloaded(_ trackID: String) -> Bool {
        downloadedIDs.contains(trackID)
    }

    func isFavorite(_ trackID: String) -> Bool {
        favoriteIDs.contains(trackID)
    }

    func isSaved(_ trackID: String) -> Bool {
        savedTracks.contains { $0.id == trackID }
    }

    func toggleFavorite(_ track: Track) {
        if favoriteIDs.contains(track.id) {
            favoriteIDs.remove(track.id)
        } else {
            favoriteIDs.insert(track.id)
            saveTrackToLibrary(track)
        }
        saveState()
    }

    func saveTrackToLibrary(_ track: Track) {
        if !savedTracks.contains(where: { $0.id == track.id }) {
            savedTracks.insert(track, at: 0)
            saveState()
        }
    }

    func removeTrackFromLibrary(_ trackID: String) {
        savedTracks.removeAll { $0.id == trackID }
        favoriteIDs.remove(trackID)
        for idx in playlists.indices {
            playlists[idx].trackIDs.removeAll { $0 == trackID }
        }
        saveState()
    }

    func recordPlayed(_ track: Track) {
        recentlyPlayed.removeAll { $0.id == track.id }
        recentlyPlayed.insert(track, at: 0)
        if recentlyPlayed.count > 40 {
            recentlyPlayed = Array(recentlyPlayed.prefix(40))
        }
        saveState()
    }

    func recordSearch(_ query: String) {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        recentSearches.removeAll { $0.caseInsensitiveCompare(clean) == .orderedSame }
        recentSearches.insert(clean, at: 0)
        if recentSearches.count > 12 {
            recentSearches = Array(recentSearches.prefix(12))
        }
        saveState()
    }

    func createPlaylist(name: String, initialTrack: Track? = nil) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var ids: [String] = []
        if let t = initialTrack {
            saveTrackToLibrary(t)
            ids.append(t.id)
        }
        playlists.insert(UserPlaylist(name: trimmed, trackIDs: ids), at: 0)
        saveState()
    }

    func addTrack(_ track: Track, to playlistID: UUID) {
        saveTrackToLibrary(track)
        if let idx = playlists.firstIndex(where: { $0.id == playlistID }) {
            if !playlists[idx].trackIDs.contains(track.id) {
                playlists[idx].trackIDs.append(track.id)
                saveState()
            }
        }
    }

    func deletePlaylist(_ playlistID: UUID) {
        playlists.removeAll { $0.id == playlistID }
        saveState()
    }

    func tracks(for playlist: UserPlaylist) -> [Track] {
        let map = Dictionary(uniqueKeysWithValues: (savedTracks + recentlyPlayed).map { ($0.id, $0) })
        return playlist.trackIDs.compactMap { map[$0] }
    }

    var favoriteTracks: [Track] {
        let all = savedTracks + recentlyPlayed
        var seen = Set<String>()
        return all.filter { t in
            guard favoriteIDs.contains(t.id), !seen.contains(t.id) else { return false }
            seen.insert(t.id)
            return true
        }
    }

    var downloadedTracks: [Track] {
        let all = savedTracks + recentlyPlayed
        var seen = Set<String>()
        return all.filter { t in
            guard downloadedIDs.contains(t.id), !seen.contains(t.id) else { return false }
            seen.insert(t.id)
            return true
        }
    }

    func downloadTrack(_ track: Track) {
        guard !downloadedIDs.contains(track.id), !downloadingIDs.contains(track.id) else { return }
        downloadingIDs.insert(track.id)
        saveTrackToLibrary(track)

        Task {
            defer {
                Task { @MainActor in self.downloadingIDs.remove(track.id) }
            }
            guard let resolved = await YouTubeMusicService.shared.resolveAudioStream(videoID: track.id),
                  !resolved.isHLS else {
                return
            }
            do {
                let (tempURL, resp) = try await URLSession.shared.download(from: resolved.url)
                guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return }
                let dest = localAudioURL(for: track.id)
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: tempURL, to: dest)
                await MainActor.run {
                    self.downloadedIDs.insert(track.id)
                }
            } catch {}
        }
    }

    func removeDownload(_ trackID: String) {
        try? FileManager.default.removeItem(at: localAudioURL(for: trackID))
        downloadedIDs.remove(trackID)
    }

    private func refreshDownloadedIDs() {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: offlineDir.path)) ?? []
        downloadedIDs = Set(files.filter { $0.hasSuffix(".m4a") }.map { $0.replacingOccurrences(of: ".m4a", with: "") })
    }

    private func saveState() {
        let state = PersistedState(
            savedTracks: savedTracks,
            favoriteIDs: Array(favoriteIDs),
            playlists: playlists,
            recentlyPlayed: recentlyPlayed,
            recentSearches: recentSearches,
            filterAICovers: filterAICovers,
            autoplayEnabled: autoplayEnabled
        )
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: stateURL, options: .atomic)
        }
    }

    private func loadState() {
        guard let data = try? Data(contentsOf: stateURL),
              let state = try? JSONDecoder().decode(PersistedState.self, from: data) else {
            return
        }
        savedTracks = state.savedTracks
        favoriteIDs = Set(state.favoriteIDs)
        playlists = state.playlists
        recentlyPlayed = state.recentlyPlayed
        recentSearches = state.recentSearches
        filterAICovers = state.filterAICovers
        autoplayEnabled = state.autoplayEnabled
    }
}
