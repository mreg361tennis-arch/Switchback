import ActivityKit
import Foundation

/// What the Lock Screen and Dynamic Island show during a hike. Shared by the app and the widget extension.
struct HikeActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var distanceM: Double
        var gainM: Double
        var progress: Double?      // 0...1 along the trail, nil without a trail
        var cueText: String?       // "In 300 ft, keep left on Soldier Pass Trail"
        var cueSymbol: String?
        var paused: Bool
        var pausedElapsed: Double? // time to show while paused
    }
    var trailName: String
    var startDate: Date
}
