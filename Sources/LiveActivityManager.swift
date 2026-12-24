import Foundation
import ActivityKit

@MainActor
final class LiveActivityManager {
    static let shared = LiveActivityManager()
    private var currentActivity: Activity<SonoraLiveActivityAttributes>?
    private var lastUpdateDate: Date = .distantPast

    private init() {}

    func startOrUpdate(
        track: Track,
        isPlaying: Bool,
        currentTime: TimeInterval,
        duration: TimeInterval,
        qualityBadge: String,
        force: Bool = false
    ) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            if force {
                AppLogger.shared.log(.warn, "Live Activities disabled or unavailable in current container")
            }
            return
        }

        // Throttle routine progress updates to every 2 seconds to save battery
        let now = Date()
        if !force && now.timeIntervalSince(lastUpdateDate) < 2.0 {
            return
        }
        lastUpdateDate = now

        let safeDur = max(duration, 1)
        let progress = min(max(currentTime / safeDur, 0), 1)
        let state = SonoraLiveActivityAttributes.ContentState(
            title: track.title,
            artist: track.artist,
            qualityBadge: qualityBadge,
            isPlaying: isPlaying,
            progress: progress,
            elapsedText: Self.fmt(currentTime),
            remainingText: Self.fmt(max(0, safeDur - currentTime))
        )

        if let existing = currentActivity, existing.attributes.trackID == track.id {
            Task {
                await existing.update(ActivityContent(state: state, staleDate: nil))
            }
            return
        }

        // End old activity if track changed
        if let old = currentActivity {
            Task {
                await old.end(nil, dismissalPolicy: .immediate)
            }
            currentActivity = nil
        }

        do {
            let attrs = SonoraLiveActivityAttributes(trackID: track.id)
            let content = ActivityContent(state: state, staleDate: nil)
            currentActivity = try Activity.request(attributes: attrs, content: content, pushType: nil)
            AppLogger.shared.log(.info, "Dynamic Island / Live Activity started for \(track.title)")
        } catch {
            AppLogger.shared.log(.warn, "Live Activity start failed: \(error.localizedDescription)")
        }
    }

    func endAll() {
        guard let act = currentActivity else { return }
        Task {
            await act.end(nil, dismissalPolicy: .immediate)
        }
        currentActivity = nil
    }

    private static func fmt(_ sec: TimeInterval) -> String {
        guard sec.isFinite && sec >= 0 else { return "0:00" }
        let total = Int(sec)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
