import ActivityKit
import SwiftUI
import WidgetKit

@main
struct ProsperoActivity: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: SessionAttributes.self) { context in
      HStack(spacing: 12) {
        Mark(stale: context.isStale).font(.title2)
        VStack(alignment: .leading, spacing: 3) {
          Text(verbatim: context.attributes.agent.rawValue).font(.headline)
          Text(context.isStale ? "状态已过期" : "进行中").font(.subheadline).foregroundStyle(.secondary)
        }
        Spacer()
        if !context.isStale { Elapsed(began: context.state.began).font(.title3.weight(.medium)) }
      }
      .padding()
      .widgetURL(context.attributes.url)
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          Label {
            Text(verbatim: context.attributes.agent.rawValue)
          } icon: { Mark(stale: context.isStale) }.font(.headline)
        }
        DynamicIslandExpandedRegion(.trailing) {
          if context.isStale { Text("状态已过期").font(.caption) }
          else { Elapsed(began: context.state.began).font(.headline) }
        }
      } compactLeading: {
        Mark(stale: context.isStale)
      } compactTrailing: {
        if context.isStale { Text("已过期").font(.caption2) }
        else { Elapsed(began: context.state.began).font(.caption).frame(width: 62) }
      } minimal: {
        Mark(stale: context.isStale)
      }
      .widgetURL(context.attributes.url)
    }
  }
}

private struct Mark: View {
  let stale: Bool

  var body: some View {
    Image(systemName: stale ? "clock.badge.questionmark" : "waveform")
      .foregroundStyle(stale ? Color.secondary : .teal)
      .accessibilityLabel(stale ? "状态已过期" : "进行中")
  }
}

private struct Elapsed: View {
  let began: Date

  var body: some View {
    Text(began, style: .timer).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7).multilineTextAlignment(.trailing)
  }
}
