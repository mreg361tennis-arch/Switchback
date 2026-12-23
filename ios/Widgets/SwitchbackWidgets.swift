import ActivityKit
import SwiftUI
import WidgetKit

@main
struct SwitchbackWidgets: WidgetBundle {
    var body: some Widget { HikeLiveActivity() }
}

private let brand = Color(red: 0.36, green: 0.78, blue: 0.45)

private func miles(_ m: Double) -> String { String(format: "%.2f", m / 1609.344) }
private func feet(_ m: Double) -> String { "\(Int((m * 3.28084).rounded()))" }

private struct Clock: View {
    var attributes: HikeActivityAttributes
    var state: HikeActivityAttributes.ContentState
    var body: some View {
        if state.paused, let e = state.pausedElapsed {
            let s = Int(e)
            Text(s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60))
        } else {
            Text(timerInterval: attributes.startDate...Date.distantFuture, countsDown: false)
        }
    }
}

struct HikeLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: HikeActivityAttributes.self) { ctx in
            LockScreenView(attributes: ctx.attributes, state: ctx.state)
                .activityBackgroundTint(Color.black.opacity(0.85))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { ctx in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Clock(attributes: ctx.attributes, state: ctx.state).font(.title3.weight(.semibold)).monospacedDigit()
                        Text("Time").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("\(miles(ctx.state.distanceM)) mi").font(.title3.weight(.semibold)).monospacedDigit()
                        Text("\(feet(ctx.state.gainM)) ft gain").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        if let cue = ctx.state.cueText {
                            Label(cue, systemImage: ctx.state.cueSymbol ?? "arrow.up").font(.subheadline.weight(.medium)).lineLimit(1)
                        } else {
                            Text(ctx.attributes.trailName).font(.subheadline).lineLimit(1)
                        }
                        if let p = ctx.state.progress { ProgressView(value: p).tint(brand) }
                    }
                }
            } compactLeading: {
                Image(systemName: ctx.state.cueSymbol ?? "figure.hiking").foregroundStyle(brand)
            } compactTrailing: {
                Text("\(miles(ctx.state.distanceM)) mi").monospacedDigit().foregroundStyle(brand)
            } minimal: {
                Image(systemName: "figure.hiking").foregroundStyle(brand)
            }
        }
    }
}

private struct LockScreenView: View {
    var attributes: HikeActivityAttributes
    var state: HikeActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "figure.hiking").font(.title3).foregroundStyle(brand)
                Rectangle().fill(.white.opacity(0.4)).frame(width: 1, height: 20)
                Text(attributes.trailName).font(.headline).lineLimit(1)
                Spacer()
                if state.paused { Text("Paused").font(.caption.weight(.semibold)).foregroundStyle(.orange) }
            }
            // three equal columns: the running clock's text takes more width than it shows, so spacers
            // between the stats couldn't even out the gaps
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                stat(label: "Time") { Clock(attributes: attributes, state: state).multilineTextAlignment(.leading) }
                stat(label: "Distance") { Text(miles(state.distanceM)) + Text(" mi").font(.headline) }
                stat(label: "Elev. gain") { Text(feet(state.gainM)) + Text(" ft").font(.headline) }
            }
            if let cue = state.cueText {
                Label(cue, systemImage: state.cueSymbol ?? "arrow.up").font(.subheadline.weight(.medium)).lineLimit(1)
            }
            if let p = state.progress {
                ProgressView(value: p).tint(brand).scaleEffect(x: 1, y: 2.2, anchor: .center)
            }
        }
        .foregroundStyle(.white)
        .padding(16)
    }

    private func stat<V: View>(label: String, @ViewBuilder _ value: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            value().font(.system(size: 28, weight: .bold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.6)   // fits 1:23:45, 12.34 mi and 3210 ft
            Text(label).font(.subheadline).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
