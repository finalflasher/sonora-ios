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
                .tint(Color(red: 0.98, green: 0.18, blue: 0.28))
                .preferredColorScheme(.dark)
                .onAppear {
                    player.attachLibrary(library)
                }
        }
    }
}
