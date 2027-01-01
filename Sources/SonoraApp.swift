import SwiftUI

@main
struct SonoraApp: App {
    @StateObject private var library = LibraryStore()
    @StateObject private var player = AudioPlayerManager()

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
        }
    }
}
