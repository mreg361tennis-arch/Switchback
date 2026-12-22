import ActivityKit
import Foundation

/// Starts, updates and ends the hike's Live Activity. Every call is safe when Live Activities are off
/// or the widget extension is missing (for example the IPA built without it): they just do nothing.
@MainActor
final class LiveActivityController {
    private var activity: Activity<HikeActivityAttributes>?
    private var lastState: HikeActivityAttributes.ContentState?
    private var lastUpdate = Date.distantPast
    private(set) var lastError: String?

    var isRunning: Bool { activity != nil }

    func start(trailName: String, startDate: Date, state: HikeActivityAttributes.ContentState) {
        end()
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { lastError = "Live Activities are off"; return }
        do {
            activity = try Activity.request(attributes: HikeActivityAttributes(trailName: trailName, startDate: startDate),
                                            content: .init(state: state, staleDate: nil))
            lastState = state
            lastUpdate = Date()
        } catch {
            lastError = error.localizedDescription
            activity = nil
        }
    }

    /// Sends a new state at most every 10 seconds, or at once when the turn or pause changes.
    func update(_ state: HikeActivityAttributes.ContentState) {
        guard let activity else { return }
        let urgent = state.cueText != lastState?.cueText || state.paused != lastState?.paused
        guard urgent || Date().timeIntervalSince(lastUpdate) >= 10 else { return }
        lastState = state
        lastUpdate = Date()
        Task { await activity.update(.init(state: state, staleDate: nil)) }
    }

    func end() {
        guard let a = activity else { return }
        activity = nil
        Task { await a.end(nil, dismissalPolicy: .immediate) }
    }
}
