import SwiftUI

@main
struct SonoraApp: App {
    @StateObject private var library = LibraryStore()
    @StateObject private var player = AudioPlayerManager()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(library)
                .environmentObject(player)
                .tint(player.accentColor)
                .preferredColorScheme(.dark)
                .onAppear {
                    player.attachLibrary(library)
                    library.syncYTLikedSongsIfSignedIn()
                }
                .onChange(of: scenePhase) { _, phase in
                    library.downloadProgressStore.setAppActive(phase == .active)
                    if phase == .inactive || phase == .background {
                        player.savePlaybackState(immediate: true)
                    }
                }
        }
    }
}
