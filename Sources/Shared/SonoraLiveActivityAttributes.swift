import Foundation
import ActivityKit

struct SonoraLiveActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        var title: String
        var artist: String
        var qualityBadge: String
        var isPlaying: Bool
        var progress: Double // 0.0 ... 1.0
        var elapsedText: String
        var remainingText: String
    }

    var trackID: String
}
